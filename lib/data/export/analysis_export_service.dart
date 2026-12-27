import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../domain/ai/ai_analysis.dart';
import '../../domain/export/analysis_export.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../../domain/study/learning_stats.dart';

/// 分析导出落盘：写到应用文档目录，再由页面交给系统「保存到…」。
///
/// 导出内容只来自 [buildAnalysisExport]：统计数字与 AI 建议文本，
/// 没有 API Key、没有安全存储引用，也没有任何请求头。
class FileAnalysisExportService implements AnalysisExportPort {
  const FileAnalysisExportService();

  @override
  Future<AnalysisExportOutcome> export({
    required AnalysisExportFormat format,
    required LearningStats stats,
    required List<AiAnalysisRecord> records,
    required DateTime exportedAt,
  }) async {
    final content = buildAnalysisExport(
      bundle: AnalysisExportBundle(
        stats: stats,
        records: records,
        exportedAt: exportedAt,
      ),
      format: format,
    );
    final documents = await getApplicationDocumentsDirectory();
    final directory = Directory(p.join(documents.path, 'wordbook_exports'));
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, content.fileName));
    await file.writeAsBytes(utf8.encode(content.content), flush: true);
    return AnalysisExportOutcome(
      path: file.path,
      fileName: content.fileName,
      format: content.format,
    );
  }
}
