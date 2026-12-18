import 'dart:convert';
import 'dart:io';

import 'package:excel_plus/excel_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/clock.dart';
import '../../domain/repositories/export_port.dart';
import '../db/app_database.dart';

/// TXT / XLSX 导出。写到应用文档目录 `wordbook_exports/`，不申请额外存储权限。
class FileWordExportService implements WordExportPort {
  FileWordExportService({
    required AppDatabase database,
    Clock clock = const SystemClock(),
  })  : _database = database,
        _clock = clock;

  final AppDatabase _database;
  final Clock _clock;

  @override
  Future<ExportOutcome> exportTxt({String? bookId}) async {
    final data = await _load(bookId);
    if (data.isEmpty) throw const FileSystemException('没有可导出的单词');
    final buffer = StringBuffer();
    for (final book in data) {
      if (bookId == null) buffer.writeln('#! ${book.bookName}');
      _writeTxtBody(buffer, book);
    }
    final fileName = _fileName(bookId == null ? '背单词备份' : data.first.bookName, 'txt');
    final file = await _write(fileName, buffer.toString());
    return ExportOutcome(
      path: file.path,
      wordCount: data.fold(0, (sum, book) => sum + book.words.length),
      fileName: fileName,
    );
  }

  /// 0.8：把单元 / 小节写成 `#` `##` 标题 + 分隔线，导出后能原样导回。
  /// 无标题的匿名单元只写分隔线；默认单元（0 且无标题）不写任何标记，保持旧格式。
  static void _writeTxtBody(StringBuffer buffer, _BookExport book) {
    String? currentUnit;
    String? currentSection;
    for (final word in book.words) {
      final unitKey = '${word.unitIndex}\u0000${word.unitTitle}';
      if (currentUnit != unitKey) {
        currentUnit = unitKey;
        currentSection = null;
        if (word.unitTitle != null || word.unitIndex != 0) {
          if (word.unitTitle != null) buffer.writeln('# ${word.unitTitle}');
          buffer.writeln('=' * 12);
        }
      }
      final sectionKey = '${word.sectionIndex}\u0000${word.sectionTitle}';
      if (currentSection != sectionKey) {
        currentSection = sectionKey;
        if (word.sectionTitle != null || word.sectionIndex != 0) {
          if (word.sectionTitle != null) buffer.writeln('## ${word.sectionTitle}');
          buffer.writeln('-' * 8);
        }
      }
      buffer.writeln('${word.word}|${word.primaryText ?? ''}');
    }
  }

  @override
  Future<ExportOutcome> exportXlsx({String? bookId}) async {
    final data = await _load(bookId);
    if (data.isEmpty) throw const FileSystemException('没有可导出的词书');
    final excel = Excel.createExcel();
    final usedNames = <String>{};
    var first = true;
    for (final book in data) {
      final name = _sheetName(book.bookName, usedNames);
      if (first) {
        excel.rename('Sheet1', name);
        first = false;
      }
      final sheet = excel[name];
      sheet.appendRow([
        TextCellValue('单词'),
        TextCellValue('主释义'),
        TextCellValue('补充释义'),
        TextCellValue('主释义来源'),
      ]);
      for (final word in book.words) {
        final supplements = word.definitions
            .skip(1)
            .map((definition) => '${definition.text}[${_sourceLabel(definition.source)}]')
            .join('；');
        sheet.appendRow([
          TextCellValue(word.word),
          TextCellValue(word.primaryText ?? ''),
          TextCellValue(supplements),
          TextCellValue(word.primarySource?.dbValue ?? ''),
        ]);
      }
    }
    final fileName = _fileName(bookId == null ? '背单词备份' : data.first.bookName, 'xlsx');
    final bytes = excel.save();
    if (bytes == null) throw const FileSystemException('Excel 生成失败');
    final file = await _writeBytes(fileName, bytes);
    return ExportOutcome(
      path: file.path,
      wordCount: data.fold(0, (sum, book) => sum + book.words.length),
      fileName: fileName,
    );
  }

  @override
  Future<String> plainText({String? bookId}) async {
    final data = await _load(bookId);
    if (data.isEmpty) throw const FileSystemException('没有可导出的单词');
    final buffer = StringBuffer();
    for (final book in data) {
      if (bookId == null) buffer.writeln('#! ${book.bookName}');
      _writeTxtBody(buffer, book);
    }
    return buffer.toString();
  }

  @override
  Future<ExportOutcome> exportAnkiTsv({String? bookId}) async {
    final data = await _load(bookId);
    if (data.isEmpty) throw const FileSystemException('没有可导出的单词');
    final buffer = StringBuffer()
      // Anki 的文本导入靠这几行识别分隔符、纯文本字段与列名（列名用同一分隔符连接）。
      ..writeln('#separator:tab')
      ..writeln('#html:false')
      ..writeln('#columns:单词\t释义');
    for (final book in data) {
      for (final word in book.words) {
        final text = word.definitions.isEmpty
            ? (word.primaryText ?? '')
            : word.definitions.map((definition) => definition.text).join('；');
        // 字段内不能出现制表符/换行，否则 Anki 会把一条记录拆成两条。
        final safe = text.replaceAll(RegExp(r'[\t\r\n]+'), ' ').trim();
        buffer.writeln('${word.word}\t$safe');
      }
    }
    final fileName = _fileName(
      bookId == null ? 'Anki卡片' : '${data.first.bookName}_Anki卡片',
      'txt',
    );
    final file = await _write(fileName, buffer.toString());
    return ExportOutcome(
      path: file.path,
      wordCount: data.fold(0, (sum, book) => sum + book.words.length),
      fileName: fileName,
    );
  }

  Future<List<_BookExport>> _load(String? bookId) async {
    final db = await _database.database;
    final args = <Object?>[];
    final filter = bookId == null ? '' : 'AND i.word_book_id = ?';
    if (bookId != null) args.add(bookId);

    final itemRows = await db.rawQuery(
      '''SELECT i.id, i.word, i.word_book_id, i.unit_index, i.unit_title,
                i.section_index, i.section_title,
                b.name AS book_name, b.sort_order
         FROM word_item i
         JOIN word_book b ON b.id = i.word_book_id
         WHERE i.deleted_at IS NULL AND b.deleted_at IS NULL $filter
         ORDER BY b.sort_order ASC, b.created_at ASC,
                  i.unit_index ASC, i.section_index ASC, i.position ASC, i.created_at ASC''',
      args,
    );
    final definitionRows = await db.rawQuery(
      '''SELECT d.word_item_id, d.text, d.source, d.position
         FROM word_definition d
         JOIN word_item i ON i.id = d.word_item_id
         WHERE d.deleted_at IS NULL AND i.deleted_at IS NULL $filter
         ORDER BY CASE d.source WHEN 'user_import' THEN 0 WHEN 'local_dict' THEN 1 ELSE 2 END,
                  d.position ASC, d.created_at ASC''',
      args,
    );
    final definitionsByItem = <String, List<_ExportDefinition>>{};
    for (final row in definitionRows) {
      definitionsByItem.putIfAbsent(row['word_item_id'] as String, () => []).add(
            _ExportDefinition(
              text: row['text'] as String,
              source: row['source'] as String,
            ),
          );
    }

    final books = <String, _BookExport>{};
    for (final row in itemRows) {
      final bookId = row['word_book_id'] as String;
      final book = books.putIfAbsent(bookId, () => _BookExport(row['book_name'] as String));
      final definitions = definitionsByItem[row['id']] ?? const [];
      book.words.add(_ExportWord(
        word: row['word'] as String,
        unitIndex: (row['unit_index'] as num?)?.toInt() ?? 0,
        unitTitle: row['unit_title'] as String?,
        sectionIndex: (row['section_index'] as num?)?.toInt() ?? 0,
        sectionTitle: row['section_title'] as String?,
        definitions: definitions
            .map((definition) => _ExportDefinition(
                  text: definition.text,
                  source: definition.source,
                ))
            .toList(growable: false),
      ));
    }
    return books.values.toList(growable: false);
  }

  Future<File> _write(String fileName, String content) =>
      _writeBytes(fileName, utf8.encode(content));

  Future<File> _writeBytes(String fileName, List<int> bytes) async {
    final documents = await getApplicationDocumentsDirectory();
    final directory = Directory(p.join(documents.path, 'wordbook_exports'));
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, fileName));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  String _fileName(String base, String extension) {
    final now = _clock.now();
    final date =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    // 带上时分秒：同一天导出两次不会覆盖掉上午那份备份。
    final time = '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}';
    final safe = base.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return '${safe}_${date}_$time.$extension';
  }

  static String _sheetName(String name, Set<String> used) {
    var base = name.replaceAll(RegExp(r'[\\/:*?"\[\]]'), '_');
    if (base.isEmpty) base = '词书';
    if (base.length > 28) base = base.substring(0, 28);
    var candidate = base;
    var index = 2;
    while (!used.add(candidate)) {
      candidate = '${base}_$index';
      index++;
    }
    return candidate;
  }

  static String _sourceLabel(String source) => switch (source) {
        'user_import' => '我导入',
        'local_dict' => '内置词库',
        'ai' => 'AI',
        _ => source,
      };
}

class _BookExport {
  _BookExport(this.bookName);

  final String bookName;
  final List<_ExportWord> words = [];
}

class _ExportWord {
  _ExportWord({
    required this.word,
    required this.definitions,
    this.unitIndex = 0,
    this.unitTitle,
    this.sectionIndex = 0,
    this.sectionTitle,
  });

  final String word;
  final List<_ExportDefinition> definitions;
  final int unitIndex;
  final String? unitTitle;
  final int sectionIndex;
  final String? sectionTitle;

  String? get primaryText => definitions.isEmpty ? null : definitions.first.text;

  _ExportDefinition? get primarySource => definitions.isEmpty ? null : definitions.first;
}

class _ExportDefinition {
  const _ExportDefinition({required this.text, required this.source});

  final String text;
  final String source;

  String get dbValue => source;
}
