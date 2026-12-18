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

  test('手写的 # 行按单元标题处理，不再是注释', () {
    const parser = TextTableParser();
    final table = parser.parse(
      '# 四级核心\nabandon|v. 放弃\n# 考研核心\nability|n. 能力\n',
    );
    expect(table.rows.map((row) => row.cells.first), ['abandon', 'ability']);
    expect(table.rows.map((row) => row.unitTitle), ['四级核心', '考研核心']);
    expect(table.rows.map((row) => row.unitIndex), [1, 2]);
    expect(table.issues, isEmpty);
  });

  test('#! 书籍分隔行被跳过，不会变成单元标题', () {
    const parser = TextTableParser();
    final table = parser.parse(
      '#! 四级核心\n'
      '# 第一单元\n'
      'abandon|v. 放弃\n'
      '#! 考研核心\n'
      '# 第二单元\n'
      'ability|n. 能力\n',
    );
    expect(table.rows.map((row) => row.cells.first), ['abandon', 'ability']);
    // 书籍名不进入单元标题，只有真正的 `# 单元` 才算
    expect(table.rows.map((row) => row.unitTitle).toSet(), {'第一单元', '第二单元'});
    expect(
      table.issues.where((i) => i.code == ImportIssueCode.commentSkipped),
      hasLength(2),
    );
  });

  test('分隔线不产生词条：长短线只切分组', () {
    const parser = TextTableParser();
    final table = parser.parse(
      '============\n'
      'abandon|v. 放弃\n'
      'ability|n. 能力\n'
      '------\n'
      'absorb|v. 吸收\n',
    );
    expect(table.rows.map((row) => row.cells.first), ['abandon', 'ability', 'absorb']);
    expect(table.rows.map((row) => row.unitIndex), [1, 1, 1]);
    expect(table.rows.map((row) => row.sectionIndex), [0, 0, 1]);
    expect(table.ignoredLongSeparators, 0);
  });

  test('长线与短线分层：≥10 / —=*# 是单元，3~9 的 -_~. 是小节', () {
    const parser = TextTableParser();
    final table = parser.parse(
      '# 单元一\n'
      'abandon|v. 放弃\n'
      'ability|n. 能力\n'
      'absorb|v. 吸收\n'
      '-----\n'
      'accent|n. 口音\n'
      'access|n. 通道\n'
      '==========\n'
      'adapt|v. 适应\n'
      'admit|v. 承认\n'
      'admire|v. 钦佩\n',
    );
    expect(table.rows.map((row) => row.unitIndex).toSet(), {1, 2});
    // 第一单元：标题后 1 个默认分组 + `-----` 之后第 2 组；第二单元重新从 0 开始
    expect(
      table.rows.map((row) => row.sectionIndex).toList(),
      [0, 0, 0, 1, 1, 0, 0, 0],
    );
    expect(table.rows.map((row) => row.unitTitle).toSet(), {'单元一', null});
  });

  test('每词后都跟长线：判定为词条分隔，全部忽略、不切单元', () {
    const parser = TextTableParser();
    final text = [
      'abandon|v. 放弃',
      '==============',
      'ability|n. 能力',
      '==============',
      'absorb|v. 吸收',
      '==============',
      'accent|n. 口音',
    ].join('\n');
    final table = parser.parse(text);
    expect(table.rows, hasLength(4));
    expect(table.rows.map((row) => row.unitIndex).toSet(), {0});
    expect(table.rows.map((row) => row.cells.first).toList(), [
      'abandon',
      'ability',
      'absorb',
      'accent',
    ]);
    expect(table.ignoredLongSeparators, 3);
  });

  test('# 单元名 / ## 小节名 显式标题，标题行不计词条', () {
    const parser = TextTableParser();
    final table = parser.parse(
      '# 高频词\n'
      '## 第一组\n'
      'abandon|v. 放弃\n'
      'ability|n. 能力\n'
      '## 第二组\n'
      'absorb|v. 吸收\n',
    );
    expect(table.rows, hasLength(3));
    expect(table.rows.map((row) => row.unitTitle).toSet(), {'高频词'});
    expect(table.rows.map((row) => row.sectionTitle).toList(), [
      '第一组',
      '第一组',
      '第二组',
    ]);
    expect(
      table.rows.map((row) => row.cells.first).contains('高频词'),
      isFalse,
    );
  });

  test('标题后紧跟的装饰分隔线不重复开新组（导出可原样导回）', () {
    const parser = TextTableParser();
    final table = parser.parse(
      '# 单元一\n'
      '============\n'
      'abandon|v. 放弃\n'
      '## 小节一\n'
      '--------\n'
      'ability|n. 能力\n',
    );
    expect(table.rows.map((row) => row.unitIndex).toSet(), {1});
    expect(table.rows.map((row) => row.sectionIndex).toSet(), {0, 1});
    expect(table.rows.map((row) => row.unitTitle).toSet(), {'单元一'});
  });
}
