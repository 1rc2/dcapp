import 'dart:io';

import 'package:file_picker/file_picker.dart';

/// 把导出的备份文件交给系统「保存到…」对话框。
///
/// 为什么必须走这一步：应用文档目录是私有目录，用户在系统文件管理器里
/// 根本看不到，导出的备份等于拿不出来、也没法再导入。Android 用 SAF
/// （保存到下载/文档），iOS 用「存储到文件」。
///
/// 返回 true 表示用户完成保存，false 表示取消。
Future<bool> saveExportFile({
  required String sourcePath,
  required String fileName,
}) async {
  final source = File(sourcePath);
  final bytes = await source.readAsBytes();
  final saved = await FilePicker.saveFile(
    dialogTitle: '保存导出文件',
    fileName: fileName,
    bytes: bytes,
    mimeType: fileName.toLowerCase().endsWith('.xlsx')
        ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
        : 'text/plain',
  );
  return saved != null;
}
