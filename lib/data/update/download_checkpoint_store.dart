import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../domain/update/update_port.dart';

/// 下载断点存档：进程被系统杀掉后，重新进入还能知道「下到哪儿了」。
///
/// 为什么单独存一份 JSON 而不是只靠原生：Android 前台服务被杀后状态在
/// SharedPreferences 里，但 iOS / 应用内下载路径没有原生状态，
/// 页面要显示「已暂停 · 已下载 3.2 MB」就得靠这份存档。
///
/// 注意：真正决定续传从哪个字节开始的是**磁盘上那个半成品文件的大小**，
/// 存档只用于 UI 恢复与一致性判断，写坏了最多丢一次续传，不会装出坏包
/// （装之前一定过 sha1）。
class DownloadCheckpointStore {
  DownloadCheckpointStore(Directory directory)
    : _resolve = (() async => directory);

  /// 目录要在运行时才拿得到（path_provider 是异步的）。
  DownloadCheckpointStore.lazy(this._resolve);

  final Future<Directory> Function() _resolve;

  /// 串行化写入：进度节流写与最终状态写可能前后脚到达，不能交叉写坏文件。
  Future<void> _queue = Future<void>.value();

  static const String fileName = 'download_checkpoint.json';

  Future<File> resolveFile() async {
    final directory = await _resolve();
    return File(p.join(directory.path, fileName));
  }

  /// 读取上次的断点；文件缺失、损坏、字段不对劲都返回 null。
  Future<DownloadSnapshot?> load() async {
    try {
      final target = await resolveFile();
      if (!await target.exists()) return null;
      final raw = await target.readAsString();
      return DownloadSnapshot.tryParse(jsonDecode(raw));
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    } on Object {
      return null;
    }
  }

  Future<void> save(DownloadSnapshot snapshot) {
    return _enqueue(() async {
      try {
        final target = await resolveFile();
        final directory = target.parent;
        if (!await directory.exists()) {
          await directory.create(recursive: true);
        }
        await target.writeAsString(jsonEncode(snapshot.toJson()), flush: true);
      } on Object {
        // 存档失败不影响下载本身，下次最多丢一次 UI 恢复。
      }
    });
  }

  Future<void> clear() {
    return _enqueue(() async {
      try {
        final target = await resolveFile();
        if (await target.exists()) await target.delete();
      } on Object {
        // 删不掉就留着，load 时会因为字段不匹配被忽略。
      }
    });
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _queue.then((_) => action());
    // 单次失败不能把整条队列卡死。
    _queue = next.catchError((Object _) {});
    return next;
  }
}
