import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../domain/update/update_manifest.dart';
import '../../domain/update/update_port.dart';

class _PauseSignal implements Exception {
  const _PauseSignal();
}

/// 可续传、可换源的应用内更新下载器。
///
/// 设计取舍：
///   * 按「直链 → 镜像」顺序尝试，单个源 15s 无数据就换下一个；
///   * 换源不删文件，用 HTTP Range 从断点继续；服务端不认 Range（200）才从头下；
///   * 校验用清单里对应变体的 sha1，不匹配删包并整体重下一次，第二次仍失败就报错；
///   * 暂停/失败都保留已下载部分，用户点继续/重试还能接着下。
class ResumableDownloader {
  ResumableDownloader({
    http.Client Function()? clientFactory,
    this.stallTimeout = const Duration(seconds: 15),
    this.headerTimeout = const Duration(seconds: 15),
  }) : _clientFactory = clientFactory ?? http.Client.new;

  final http.Client Function() _clientFactory;

  /// 单源「多久没有收到数据」就换源。
  final Duration stallTimeout;

  /// 连接/响应头超时。
  final Duration headerTimeout;

  Future<DownloadOutcome> download({
    required UpdatePackage package,
    required File target,
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    final sources = _rotate(package.sources, startSource);
    if (sources.isEmpty) {
      throw const DownloadFailure('这个安装包没有可用的下载地址。');
    }

    var checksumRetried = false;
    while (true) {
      DownloadFailure? lastFailure;
      var checksumFailed = false;

      for (var index = 0; index < sources.length; index++) {
        if (isPaused()) return const DownloadOutcome.paused();
        try {
          await _fetchSource(
            uri: Uri.parse(sources[index]),
            package: package,
            target: target,
            sourceIndex: index,
            sourceCount: sources.length,
            onProgress: onProgress,
            isPaused: isPaused,
          );
          final ok = await _verify(target, package.sha1);
          if (ok) return DownloadOutcome.completed(target.path);
          // 校验失败：文件不可信，删掉后整体重下一次。
          if (await target.exists()) await target.delete();
          checksumFailed = true;
          break;
        } on _PauseSignal {
          return const DownloadOutcome.paused();
        } on DownloadFailure catch (error) {
          if (error.kind == DownloadFailureKind.storage) rethrow;
          lastFailure = error;
        } on Object {
          lastFailure = const DownloadFailure('下载中断，已保留进度，可以重试。');
        }
      }

      if (checksumFailed) {
        if (!checksumRetried) {
          checksumRetried = true;
          continue;
        }
        throw const DownloadFailure(
          '安装包校验失败（sha1 不匹配），已删除，请稍后重试。',
          kind: DownloadFailureKind.checksum,
        );
      }
      throw lastFailure ?? const DownloadFailure('所有下载源都失败了，请稍后重试。');
    }
  }

  Future<void> _fetchSource({
    required Uri uri,
    required UpdatePackage package,
    required File target,
    required int sourceIndex,
    required int sourceCount,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    final client = _clientFactory();
    RandomAccessFile? raf;
    try {
      var existing = await target.exists() ? await target.length() : 0;
      if (existing > package.size) {
        // 本地残留比清单还大，肯定不是同一份包。
        await target.delete();
        existing = 0;
      }

      final request = http.Request('GET', uri);
      // 安装包已是压缩格式，禁用传输压缩：否则 Content-Length / Range 对不上。
      request.headers['Accept-Encoding'] = 'identity';
      if (existing > 0) {
        request.headers['Range'] = 'bytes=$existing-';
      }
      final response = await client.send(request).timeout(headerTimeout);

      var offset = existing;
      var total = package.size;
      if (response.statusCode == 206) {
        final rangeTotal = _contentRangeTotal(response.headers['content-range']);
        if (rangeTotal != null && rangeTotal > 0) total = rangeTotal;
      } else if (response.statusCode == 200) {
        // 服务端不支持 Range：只能从头写，进度会回退。
        offset = 0;
        total = response.contentLength ?? package.size;
      } else if (response.statusCode == 416) {
        if (await target.exists()) await target.delete();
        throw const DownloadFailure('下载缓存与服务器文件不一致，已重新开始。');
      } else {
        throw DownloadFailure('下载源返回 HTTP ${response.statusCode}，已换源。');
      }

      raf = await target.open(mode: offset == 0 ? FileMode.write : FileMode.append);
      var received = offset;
      var windowBytes = 0;
      var windowStart = DateTime.now();
      var lastReport = DateTime.fromMillisecondsSinceEpoch(0);

      onProgress?.call(DownloadProgress(
        received: received,
        total: total,
        speed: 0,
        sourceIndex: sourceIndex,
        sourceCount: sourceCount,
      ));

      await for (final chunk in response.stream.timeout(stallTimeout)) {
        if (isPaused()) throw const _PauseSignal();
        await raf.writeFrom(chunk);
        received += chunk.length;
        windowBytes += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastReport).inMilliseconds >= 250) {
          onProgress?.call(DownloadProgress(
            received: received,
            total: total,
            speed: _speed(windowBytes, windowStart, now),
            sourceIndex: sourceIndex,
            sourceCount: sourceCount,
          ));
          windowStart = now;
          windowBytes = 0;
          lastReport = now;
        }
      }

      final end = DateTime.now();
      onProgress?.call(DownloadProgress(
        received: received,
        total: total,
        speed: _speed(windowBytes, windowStart, end),
        sourceIndex: sourceIndex,
        sourceCount: sourceCount,
      ));
    } on TimeoutException {
      throw DownloadFailure(
        '下载源 ${stallTimeout.inSeconds} 秒没有数据，已换源（进度保留）。',
      );
    } finally {
      try {
        await raf?.close();
      } finally {
        client.close();
      }
    }
  }

  /// 校验 sha1；文件不存在直接判失败。
  Future<bool> _verify(File file, String expected) async {
    if (!await file.exists()) return false;
    final digest = await sha1.bind(file.openRead()).first;
    return digest.toString().toLowerCase() == expected.toLowerCase();
  }

  static double _speed(int bytes, DateTime start, DateTime end) {
    final millis = end.difference(start).inMilliseconds;
    if (millis <= 0) return 0;
    return bytes * 1000 / millis;
  }

  static int? _contentRangeTotal(String? header) {
    if (header == null) return null;
    final slash = header.lastIndexOf('/');
    if (slash < 0 || slash == header.length - 1) return null;
    return int.tryParse(header.substring(slash + 1).trim());
  }

  static List<String> _rotate(List<String> sources, int start) {
    if (sources.isEmpty) return const [];
    final index = start % sources.length;
    return [...sources.sublist(index), ...sources.sublist(0, index)];
  }
}
