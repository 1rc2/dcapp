import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../domain/import/import_models.dart';
import 'import_flow_args.dart';

/// P05 文件导入：TXT / Excel / PDF 共用；读取前做编码与结构提示。
///
/// PDF 只解析内嵌文本层，解析在后台 isolate 完成；没有文本层的扫描件直接拒绝。
class FileImportPage extends ConsumerStatefulWidget {
  const FileImportPage({super.key, required this.bookId, this.pdfOnly = false});

  final String bookId;

  /// true = 从「PDF 词表」入口进来，只允许选择 .pdf。
  final bool pdfOnly;

  @override
  ConsumerState<FileImportPage> createState() => _FileImportPageState();
}

class _FileImportPageState extends ConsumerState<FileImportPage> {
  String? _fileName;
  Uint8List? _bytes;
  bool _parsing = false;
  String? _error;
  bool _showRaw = false;

  Future<void> _pick() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: widget.pdfOnly ? const ['pdf'] : const ['txt', 'xlsx', 'xls'],
      );
      if (file == null) return;
      final extension = (file.extension ?? '').toLowerCase();
      if (widget.pdfOnly || extension == 'pdf') {
        await _parsePdf(file);
        return;
      }
      final bytes = await file.readAsBytes();
      if (mounted) {
        setState(() {
          _fileName = file.name;
          _bytes = bytes;
          _error = null;
        });
      }
      await _parse(bytes, file.name);
    } on Object catch (error) {
      if (mounted) setState(() => _error = '打不开文件选择器，请检查系统权限后重试。（$error）');
    }
  }

  Future<void> _parse(Uint8List bytes, String fileName) async {
    if (bytes.isEmpty) {
      setState(() => _error = '文件是空的，没有可导入的内容。');
      return;
    }
    final extension = fileName.toLowerCase().split('.').last;
    final isText = extension == 'txt';
    if (isText) {
      try {
        utf8.decode(bytes, allowMalformed: false);
      } on FormatException {
        final proceed = await _askEncoding();
        if (proceed != true) return;
      }
    }

    setState(() {
      _parsing = true;
      _error = null;
    });
    try {
      final pipeline = await ref.read(importPipelineProvider.future);
      final mode = isText ? ImportMode.txt : (extension == 'xls' ? ImportMode.xls : ImportMode.xlsx);
      final preview = await pipeline.prepare(
        ImportRequest(
          mode: mode,
          bytes: bytes,
          fileName: fileName,
        ),
        wordBookId: widget.bookId,
      );
      if (!mounted) return;
      if (preview.rows.isEmpty) {
        setState(() => _error = '没有解析出任何单词。请确认 A 列是单词、B 列是释义，或 TXT 每行一个单词。');
        return;
      }
      final overview = await ref.read(bookOverviewProvider(widget.bookId).future);
      if (!mounted) return;
      unawaited(context.push(
        '/import/${widget.bookId}/preview',
        extra: ImportPreviewArgs(
          preview: preview,
          bookId: widget.bookId,
          bookName: overview?.book.name ?? '',
          existingWords: overview?.stats.total ?? 0,
        ),
      ));
    } on ImportDecodeException catch (error) {
      if (mounted) {
        setState(() => _error = switch (error.code) {
              ImportIssueCode.emptyFile => '文件是空的，没有可导入的内容。',
              ImportIssueCode.encryptedFile => '这个 Excel 有密码保护，请先取消密码再导入。',
              ImportIssueCode.corruptFile =>
                '这个文件打不开，可能已损坏或格式不对。请确认是 .txt / .xlsx / .xls 文件。',
              _ => error.message,
            });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = '文件读取失败：$error');
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  /// PDF：拿到文件路径（content URI 先落到临时文件），交给管线在 isolate 解析。
  Future<void> _parsePdf(PlatformFile file) async {
    setState(() {
      _parsing = true;
      _error = null;
      _fileName = file.name;
      _bytes = null;
    });
    try {
      var path = file.path;
      if (path == null) {
        final bytes = await file.readAsBytes();
        final dir = await getTemporaryDirectory();
        path = p.join(dir.path, 'import_${DateTime.now().millisecondsSinceEpoch}.pdf');
        await File(path).writeAsBytes(bytes, flush: true);
      }
      final size = await File(path).length();
      if (size == 0) {
        setState(() => _error = '文件是空的，没有可导入的内容。');
        return;
      }
      final cacheDir = (await getTemporaryDirectory()).path;
      final pipeline = await ref.read(importPipelineProvider.future);
      final preview = await pipeline.prepare(
        ImportRequest(
          mode: ImportMode.pdf,
          filePath: path,
          cacheDirectory: cacheDir,
          fileName: file.name,
        ),
        wordBookId: widget.bookId,
      );
      if (!mounted) return;
      if (preview.rows.isEmpty) {
        setState(() => _error = '没有从 PDF 里解析出单词，请确认是文字版的「序号｜单词｜释义」表格。');
        return;
      }
      final overview = await ref.read(bookOverviewProvider(widget.bookId).future);
      if (!mounted) return;
      unawaited(context.push(
        '/import/${widget.bookId}/preview',
        extra: ImportPreviewArgs(
          preview: preview,
          bookId: widget.bookId,
          bookName: overview?.book.name ?? '',
          existingWords: overview?.stats.total ?? 0,
        ),
      ));
    } on ImportDecodeException catch (error) {
      if (mounted) {
        setState(() => _error = switch (error.code) {
              ImportIssueCode.encryptedFile => '这个 PDF 有密码保护，请先取消密码再导入。',
              ImportIssueCode.pdfNoTextLayer =>
                '这是扫描版 PDF（没有文本层），暂不支持。请用文字版 PDF，或改用粘贴 / TXT 导入。',
              ImportIssueCode.corruptFile => '这个 PDF 打不开，可能已损坏或不是 PDF 文件。',
              _ => error.message,
            });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'PDF 解析失败：$error');
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  Future<bool?> _askEncoding() {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('编码可能不是 UTF-8'),
        content: const Text(
          'TXT 文件编码不是 UTF-8，直接读取可能乱码。建议用记事本打开 → 另存为 → 编码选 UTF-8 → 重新导入。要仍然尝试读取吗？',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('重新选择')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('仍然尝试')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final file = _bytes;
    return Scaffold(
      appBar: AppBar(title: Text(widget.pdfOnly ? 'PDF 导入' : '文件导入')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.folder_open, color: scheme.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _fileName ?? '还没有选择文件',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  if (file != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${(file.length / 1024).toStringAsFixed(1)} KB',
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _parsing ? null : _pick,
                    icon: const Icon(Icons.upload_file),
                    label: Text(_parsing ? '正在读取…' : (widget.pdfOnly ? '选择 PDF' : '选择文件')),
                  ),
                  if (_parsing) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                    const SizedBox(height: 4),
                    Text(
                      widget.pdfOnly
                          ? '正在解析 PDF 文本层「${_fileName ?? ''}」，大文件约需几秒…'
                          : '正在读取「${_fileName ?? ''}」…',
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_error!, style: TextStyle(fontSize: 13, color: scheme.onErrorContainer)),
                  if (file != null && !widget.pdfOnly)
                    TextButton(
                      onPressed: () => setState(() => _showRaw = !_showRaw),
                      child: const Text('查看原始内容'),
                    ),
                  if (_showRaw && file != null && !widget.pdfOnly)
                    Text(
                      utf8.decode(file, allowMalformed: true).split('\n').take(20).join('\n'),
                      style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Text(
            widget.pdfOnly
                ? '只支持文字版 PDF（内含文本层），扫描件需要先转成文字版；'
                    '解析后会先进预览页，确认了才写入。'
                : 'TXT 支持 UTF-8 / GBK，空行会自动跳过；Excel 读取第 1 张工作表的 A 列单词、B 列释义，'
                    'C 列及之后的内容不会导入。',
            style: TextStyle(fontSize: 12, height: 1.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          Text(
            '选择文件后，会先给你看解析结果，确认了才写入词书。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
