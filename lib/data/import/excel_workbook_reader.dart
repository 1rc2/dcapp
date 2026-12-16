import 'dart:typed_data';

import 'package:excel_plus/excel_plus.dart';

import '../../domain/import/import_models.dart';
import 'text_table_parser.dart';

/// Excel 读取适配层。
///
/// 选型：excel_plus 2.29.x 一个库同时读 .xlsx（OOXML）与 .xls（BIFF8），
/// 已核对其源码：`Excel.decodeBytes` 先看 OLE2 魔数 D0CF11E0，再走 xls 解析器，
/// 支持 LABELSST / RK / MULRK / NUMBER / FORMULA / MULBLANK 等记录，
/// 遇到 FILEPASS 会抛「Password-protected」。
/// 这样避免维护两套读取代码；若该库出现兼容问题，只需替换本文件。
///
/// 安全边界：
///   * 只读第一张工作表、只取 A/B 两列（第三列起忽略，符合 PRD）
///   * 文件 > 32MB 或行数 > 20 万直接拒绝并提示，不做静默截断
///   * 逐单元格取值，不调用 `sheet.rows`，避免异常列宽导致整行展开占内存
///   * 错误值（#REF! 等）整行排除，并在预览页报 `CELL_ERROR`
class ExcelWorkbookReader {
  const ExcelWorkbookReader();

  static const int maxFileBytes = 32 * 1024 * 1024;
  static const int maxRows = 200000;

  ParsedTable read(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const ImportDecodeException(
        code: ImportIssueCode.emptyFile,
        message: '文件为空，没有可导入的内容。',
      );
    }
    if (bytes.length > maxFileBytes) {
      throw const ImportDecodeException(
        code: ImportIssueCode.limitExceeded,
        message: 'Excel 文件超过 32MB。请拆分后分批导入，或另存为 CSV/TXT。',
      );
    }

    final Excel excel;
    try {
      excel = Excel.decodeBytes(bytes);
    } on Object catch (error) {
      final message = error.toString().toLowerCase();
      final encrypted =
          message.contains('password') || message.contains('filepass') || message.contains('encrypt');
      throw ImportDecodeException(
        code: encrypted ? ImportIssueCode.encryptedFile : ImportIssueCode.corruptFile,
        message: encrypted
            ? '该 Excel 已加密，无法读取。请取消密码后重新导出。'
            : 'Excel 解析失败，文件可能损坏或不是有效的 xls/xlsx。',
      );
    }

    if (excel.tables.isEmpty) {
      throw const ImportDecodeException(
        code: ImportIssueCode.noRows,
        message: '工作簿里没有工作表。',
      );
    }

    final sheet = excel.tables.values.first;
    if (sheet.maxRows > maxRows) {
      throw ImportDecodeException(
        code: ImportIssueCode.limitExceeded,
        message: '工作表有 ${sheet.maxRows} 行，超过 $maxRows 行上限。请拆分文件。',
      );
    }

    final issues = <RowIssue>[];
    final rows = <RawTableRow>[];
    var skippedEmpty = 0;
    var headerSkipped = false;

    for (var r = 0; r < sheet.maxRows; r++) {
      final line = r + 1; // 工作表行号，1-based，含表头
      final aValue = sheet.evaluate(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r));
      final bValue = sheet.evaluate(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r));

      final a = _cellText(aValue);
      final b = _cellText(bValue);

      if ((a == null || a.trim().isEmpty) && (b == null || b.trim().isEmpty)) {
        skippedEmpty++;
        continue;
      }

      if (aValue is CellErrorValue || bValue is CellErrorValue) {
        issues.add(RowIssue(
          line: line,
          code: ImportIssueCode.cellError,
          message: '单元格是 Excel 错误值（#REF! / #VALUE! 等），该行已排除，请修正后重新导入。',
          raw: '${a ?? ''}\t${b ?? ''}',
        ));
        continue;
      }

      final cells = <String>[a?.trim() ?? '', b?.trim() ?? ''];
      if (!headerSkipped && rows.isEmpty && TextTableParser.isHeaderRow(cells)) {
        headerSkipped = true;
        issues.add(RowIssue(
          line: line,
          code: ImportIssueCode.headerSkipped,
          message: '已识别并跳过表头行。',
          severity: IssueSeverity.info,
          raw: cells.join('\t'),
        ));
        continue;
      }

      rows.add(RawTableRow(line: line, cells: cells, raw: cells.join('\t')));
    }

    return ParsedTable(
      delimiter: ImportDelimiter.none,
      rows: rows,
      issues: issues,
      skippedEmptyRows: skippedEmpty,
      headerSkipped: headerSkipped,
    );
  }

  static String? _cellText(CellValue? value) {
    if (value == null) return null;
    return switch (value) {
      TextCellValue() => value.value.text,
      IntCellValue() => value.value.toString(),
      DoubleCellValue() => _formatDouble(value.value),
      BoolCellValue() => value.value ? 'TRUE' : 'FALSE',
      DateCellValue() => _formatDate(value.year, value.month, value.day),
      DateTimeCellValue() =>
        '${_formatDate(value.year, value.month, value.day)} '
            '${value.hour.toString().padLeft(2, '0')}:'
            '${value.minute.toString().padLeft(2, '0')}',
      TimeCellValue() =>
        '${value.hour.toString().padLeft(2, '0')}:'
        '${value.minute.toString().padLeft(2, '0')}',
      FormulaCellValue() => value.cachedValue,
      CellErrorValue() => null,
    };
  }

  static String _formatDouble(double value) {
    if (value == value.roundToDouble() && value.abs() < 1e15) {
      return value.round().toString();
    }
    return value.toString();
  }

  static String _formatDate(int year, int month, int day) =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';
}
