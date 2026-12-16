import '../../domain/import/import_models.dart';

/// 预览页路由参数。使用 extra 传递内存对象，避免把 1 万行写进 URL。
class ImportPreviewArgs {
  const ImportPreviewArgs({
    required this.preview,
    required this.bookId,
    required this.bookName,
    required this.existingWords,
  });

  final ImportPreview preview;
  final String bookId;
  final String bookName;
  final int existingWords;
}

class ImportResultArgs {
  const ImportResultArgs({
    required this.result,
    required this.preview,
    required this.bookId,
    required this.bookName,
  });

  final ImportCommitResult result;
  final ImportPreview preview;
  final String bookId;
  final String bookName;
}
