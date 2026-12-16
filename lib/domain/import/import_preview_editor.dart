import '../../core/text/word_normalizer.dart';
import '../entities/word_definition.dart';
import 'import_models.dart';
import 'import_preview_builder.dart';

/// 预览页的纯编辑逻辑：改释义、删行、勾选、自动去重。
///
/// 放在 domain 层是为了让widget只做展示，所有数字口径都能被单测覆盖。
class ImportPreviewEditor {
  const ImportPreviewEditor();

  ImportPreview updateDefinition(ImportPreview preview, int line, String text) {
    final normalized = normalizeDefinitionDisplay(text);
    final rows = preview.rows.map((row) {
      if (row.line != line) return row;
      if (normalized.isEmpty) {
        return row.copyWith(
          definition: null,
          definitionSource: null,
          issues: [
            ...row.issues,
            RowIssue(
              line: row.line,
              code: ImportIssueCode.missingDefinition,
              message: '释义不能全是空格。',
              severity: IssueSeverity.warning,
            ),
          ],
        );
      }
      return row.copyWith(
        definition: normalized,
        definitionSource: DefinitionSource.userImport,
        issues: row.issues
            .where((issue) => issue.code != ImportIssueCode.missingDefinition)
            .toList(growable: false),
      );
    }).toList(growable: false);
    return _withRows(preview, rows);
  }

  ImportPreview deleteRow(ImportPreview preview, int line) {
    final rows = preview.rows.where((row) => row.line != line).toList(growable: false);
    return _withRows(preview, rows);
  }

  ImportPreview setSelected(ImportPreview preview, int line, bool selected) {
    final rows = preview.rows
        .map((row) => row.line == line ? row.copyWith(selected: selected) : row)
        .toList(growable: false);
    return _withRows(preview, rows);
  }

  /// 自动去重：本次导入内部同词合并为一条。
  ///
  /// 释义不丢：主释义优先用户来源，其余全部作为补充释义并存；
  /// 两条用户释义不同时由界面先弹窗确认，不自动覆盖。
  ImportPreview autoDedupe(ImportPreview preview) {
    final result = <PreviewRow>[];
    final grouped = <String, List<PreviewRow>>{};
    for (final row in preview.rows) {
      if (row.importable && row.selected && row.wordKey.isNotEmpty) {
        grouped.putIfAbsent(row.wordKey, () => []).add(row);
      } else {
        result.add(row);
      }
    }

    for (final entry in grouped.entries) {
      final rows = entry.value;
      if (rows.length == 1) {
        result.add(rows.first);
        continue;
      }
      final definitions = <PreviewDefinition>[
        for (final row in rows)
          if (!row.missingDefinition)
            PreviewDefinition(text: row.definition!.trim(), source: row.definitionSource!),
        for (final row in rows) ...row.supplements,
      ];
      final deduped = <String, PreviewDefinition>{};
      for (final definition in definitions) {
        deduped.putIfAbsent(normalizeDefinitionKey(definition.text), () => definition);
      }
      final ordered = deduped.values.toList(growable: false)
        ..sort((a, b) => a.source.displayPriority.compareTo(b.source.displayPriority));
      final primary = ordered.isEmpty ? null : ordered.first;
      final base = rows.first.copyWith(
        definition: primary?.text,
        definitionSource: primary?.source,
        supplements: primary == null ? const [] : ordered.skip(1).toList(growable: false),
        duplicateInBatch: false,
        issues: rows.first.issues
            .where((issue) => issue.code != ImportIssueCode.duplicateInBatch)
            .toList(growable: false),
      );
      result.add(base);    }

    result.sort((a, b) => a.line.compareTo(b.line));
    return _withRows(preview, result);
  }

  /// 自动去重前检查：同词存在多条文本不同的用户释义。
  int conflictingUserGroups(ImportPreview preview) {
    final groups = <String, Set<String>>{};
    for (final row in preview.rows) {
      if (!row.importable || !row.selected || row.missingDefinition) continue;
      if (row.definitionSource != DefinitionSource.userImport) continue;
      groups.putIfAbsent(row.wordKey, () => <String>{}).add(normalizeDefinitionKey(row.definition!));
    }
    return groups.values.where((texts) => texts.length > 1).length;
  }

  ImportPreview _withRows(ImportPreview preview, List<PreviewRow> rows) {
    final lines = rows.map((row) => row.line).toSet();
    return preview.copyWith(
      rows: rows,
      issues: preview.issues.where((issue) => lines.contains(issue.line)).toList(growable: false),
      stats: computeImportStats(
        rows,
        totalRows: rows.length,
        skippedEmptyRows: preview.stats.skippedEmptyRows,
      ),
    );
  }
}
