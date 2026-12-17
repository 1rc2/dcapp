import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/import/text_table_parser.dart';
import 'package:wordbook/domain/import/import_models.dart';

void main() {
  const parser = TextTableParser();

  test('竖线分隔 + 表头跳过 + 行号', () {
    final table = parser.parse(
      '单词|释义\n'
      'abandon|v.放弃\n'
      '\n'
      'absorb|v.吸收；使全神贯注\n',
    );
    expect(table.delimiter, ImportDelimiter.pipe);
    expect(table.headerSkipped, isTrue);
    expect(table.skippedEmptyRows, 1);
    expect(table.rows.length, 2);
    expect(table.rows[0].line, 2);
    expect(table.rows[1].line, 4);
    expect(table.rows[1].cells, ['absorb', 'v.吸收；使全神贯注']);
  });

  test('仅单词列表识别为无分隔符', () {
    final table = parser.parse('ability\nabnormal\nabolish\n');
    expect(table.delimiter, ImportDelimiter.none);
    expect(table.rows.every((r) => r.cells.length == 1), isTrue);
  });

  test('Tab 分隔（Excel 复制粘贴）', () {
    final table = parser.parse('abundant\tadj.大量的\naccelerate\tv.加速\n');
    expect(table.delimiter, ImportDelimiter.tab);
    expect(table.rows.first.cells, ['abundant', 'adj.大量的']);
  });

  test('释义里带竖线不会把释义截断', () {
    final table = parser.parse('access|n.通道|机会\n');
    expect(table.rows.first.cells, ['access', 'n.通道|机会']);
  });

  test('CSV 引号与逗号', () {
    final table = parser.parse(
      '"abandon","v. to give up, to leave"\n"ability","n. 能力"\n',
    );
    expect(table.rows.first.cells, ['abandon', 'v. to give up, to leave']);
  });

  test('混合分隔符降级为逐行判断', () {
    final table = parser.parse('abandon|v.放弃\nabsorb\tv.吸收\nability\n');
    expect(table.delimiter, ImportDelimiter.mixed);
    expect(table.rows[0].cells.length, 2);
    expect(table.rows[1].cells.length, 2);
    expect(table.rows[2].cells.length, 1);
  });

  test('超长行被拦截并报行号', () {
    final table = parser.parse('abandon|${'x' * 3000}\n');
    expect(table.rows, isEmpty);
    expect(table.issues.single.code, ImportIssueCode.rowTooLong);
    expect(table.issues.single.line, 1);
  });

  test('表头不能误伤单词 word 本身', () {
    final table = parser.parse('word\n');
    expect(table.headerSkipped, isFalse);
    expect(table.rows.single.cells.single, 'word');
  });

  test('CRLF / CR / LF 混用：行号仍是物理行号', () {
    final table = parser.parse('\r\nabandon|v. 放弃\r\n\r\nabsorb|v. 吸收\r');
    expect(table.rows.map((r) => r.line).toList(), [2, 4]);
    expect(table.rows.map((r) => r.cells.first).toList(), [
      'abandon',
      'absorb',
    ]);
    expect(table.skippedEmptyRows, 2);
  });

  test('行首空行占用行号，错误行号与用户看到的行一致', () {
    final table = parser.parse('\n\nabandon|v. 放弃\n\n\nabsorb|v. 吸收\n');
    expect(table.rows.first.line, 3);
    expect(table.rows.last.line, 6);
  });

  test('首尾空格被 trim，释义里的逗号不被当作分隔符', () {
    final table = parser.parse('  abandon  |  v. 放弃, 抛弃  \n');
    expect(table.rows.single.cells, ['abandon', 'v. 放弃, 抛弃']);
  });

  test('空输入不产生行，也不抛错', () {
    final table = parser.parse('');
    expect(table.rows, isEmpty);
    expect(table.issues, isEmpty);
    expect(table.delimiter, ImportDelimiter.none);
  });

  test('单行超长是错误行，其余行仍然解析（不静默丢整份文件）', () {
    final table = parser.parse(
      'abandon|v. 放弃\nlong|${'x' * 2100}\nabsorb|v. 吸收\n',
    );
    expect(table.rows.length, 2);
    expect(table.issues.single.line, 2);
    expect(table.issues.single.code, ImportIssueCode.rowTooLong);
  });

  test('导出 TXT 的 # 书名分节行会被跳过，备份可以重新导入', () {
    const parser = TextTableParser();
    final table = parser.parse(
      '# 四级核心\nabandon|v. 放弃\n# 考研核心\nability|n. 能力\n',
    );
    expect(table.rows.map((row) => row.cells.first), ['abandon', 'ability']);
    expect(
      table.issues.where(
        (issue) => issue.code == ImportIssueCode.commentSkipped,
      ),
      hasLength(2),
    );
  });
}
