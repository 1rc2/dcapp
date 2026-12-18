import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wordbook/data/update/update_downloader.dart';
import 'package:wordbook/domain/update/update_manifest.dart';
import 'package:wordbook/domain/update/update_port.dart';

/// 本地假源：验证换源、Range 续传、超时与 sha1 失败链路。
class _FakeSource {
  _FakeSource(this.server);

  final HttpServer server;

  String get url => 'http://${server.address.host}:${server.port}/app.apk';

  static Future<_FakeSource> start(
    Future<void> Function(HttpRequest request) handler,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      try {
        await handler(request);
      } catch (_) {
        // 客户端中途断开是这些用例的常态，忽略写失败。
        try {
          await request.response.close();
        } catch (_) {}
      }
    });
    return _FakeSource(server);
  }

  Future<void> close() => server.close(force: true);
}

const _bytesLength = 64 * 1024;

List<int> _payload() => List<int>.generate(_bytesLength, (i) => i % 251);

int? _rangeStart(HttpRequest request) {
  final raw = request.headers.value(HttpHeaders.rangeHeader);
  if (raw == null || !raw.startsWith('bytes=')) return null;
  return int.tryParse(raw.substring('bytes='.length).split('-').first);
}

Future<void> _serve(HttpRequest request, List<int> bytes) async {
  final start = _rangeStart(request) ?? 0;
  if (start >= bytes.length) {
    request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
    await request.response.close();
    return;
  }
  final body = bytes.sublist(start);
  request.response.statusCode = start > 0 ? HttpStatus.partialContent : HttpStatus.ok;
  if (start > 0) {
    request.response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-${bytes.length - 1}/${bytes.length}',
    );
  }
  request.response.contentLength = body.length;
  request.response.add(body);
  await request.response.close();
}

void main() {
  late Directory dir;
  late File target;
  late String sha1Hex;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wordbook_dl_');
    target = File(p.join(dir.path, 'app.apk'));
    sha1Hex = sha1.convert(_payload()).toString();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  UpdatePackage packageWith(List<String> sources, {String? sha}) => UpdatePackage(
        url: sources.first,
        mirrors: sources.skip(1).toList(),
        size: _bytesLength,
        sha1: sha ?? sha1Hex,
      );

  ResumableDownloader downloader({Duration stall = const Duration(seconds: 2)}) {
    return ResumableDownloader(
      stallTimeout: stall,
      headerTimeout: const Duration(seconds: 2),
    );
  }

  test('首选源 500：自动换镜像并下载成功', () async {
    final bad = await _FakeSource.start((request) async {
      request.response.statusCode = HttpStatus.internalServerError;
      await request.response.close();
    });
    final good = await _FakeSource.start((request) => _serve(request, _payload()));

    final progress = <DownloadProgress>[];
    final outcome = await downloader().download(
      package: packageWith([bad.url, good.url]),
      target: target,
      onProgress: progress.add,
      isPaused: () => false,
    );

    expect(outcome.paused, isFalse);
    expect(await target.readAsBytes(), _payload());
    expect(progress, isNotEmpty);
    expect(progress.last.received, _bytesLength);
    expect(progress.last.sourceIndex, 1);

    await bad.close();
    await good.close();
  });

  test('Range 续传：已有前半段时只请求剩余部分', () async {
    final partial = _payload().sublist(0, 10000);
    await target.writeAsBytes(partial);

    var seenRange = '';
    final source = await _FakeSource.start((request) async {
      seenRange = request.headers.value(HttpHeaders.rangeHeader) ?? '';
      await _serve(request, _payload());
    });

    final outcome = await downloader().download(
      package: packageWith([source.url]),
      target: target,
      isPaused: () => false,
    );

    expect(seenRange, 'bytes=10000-');
    expect(await target.readAsBytes(), _payload());
    expect(outcome.path, target.path);
    await source.close();
  });

  test('某个源占着连接不吐数据：超时后换源，最终完成', () async {
    final stall = await _FakeSource.start((request) async {
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = _bytesLength;
      request.response.add(_payload().sublist(0, 128));
      await request.response.flush();
      // 挂着不结束，模拟国内网络被墙的半开连接。
      await Future<void>.delayed(const Duration(seconds: 5));
    });
    final good = await _FakeSource.start((request) => _serve(request, _payload()));

    final outcome = await downloader(stall: const Duration(milliseconds: 300)).download(
      package: packageWith([stall.url, good.url]),
      target: target,
      isPaused: () => false,
    );

    expect(outcome.paused, isFalse);
    expect(await target.readAsBytes(), _payload());
    await stall.close();
    await good.close();
  });

  test('源传到一半卡住：保留进度，换源用 Range 续上', () async {
    final flaky = await _FakeSource.start((request) async {
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = _bytesLength;
      request.response.add(_payload().sublist(0, 32768));
      await request.response.flush();
      // 半开连接：数据停在 8KB 不再来，模拟运营商掐连接 / 被墙。
      await Future<void>.delayed(const Duration(seconds: 5));
    });
    var resumedRange = '';
    final good = await _FakeSource.start((request) async {
      resumedRange = request.headers.value(HttpHeaders.rangeHeader) ?? '';
      await _serve(request, _payload());
    });

    final outcome = await downloader(stall: const Duration(milliseconds: 300)).download(
      package: packageWith([flaky.url, good.url]),
      target: target,
      isPaused: () => false,
    );

    expect(outcome.paused, isFalse);
    expect(resumedRange, startsWith('bytes='));
    expect(resumedRange, isNot('bytes=$_bytesLength-'));
    expect(await target.readAsBytes(), _payload());
    await flaky.close();
    await good.close();
  });

  test('sha1 不匹配：删包并从第一个源整体重下一次', () async {
    var requests = 0;
    final source = await _FakeSource.start((request) async {
      requests++;
      await _serve(request, _payload());
    });

    await expectLater(
      downloader().download(
        package: packageWith([source.url], sha: List.filled(40, 'a').join()),
        target: target,
        isPaused: () => false,
      ),
      throwsA(isA<DownloadFailure>().having((e) => e.isChecksum, 'isChecksum', isTrue)),
    );
    expect(requests, 2);
    expect(await target.exists(), isFalse);
    await source.close();
  });

  test('暂停保留进度，继续时从断点恢复', () async {
    var paused = false;
    var resumeRange = '';
    final source = await _FakeSource.start((request) async {
      final start = _rangeStart(request) ?? 0;
      if (start > 0) {
        resumeRange = request.headers.value(HttpHeaders.rangeHeader) ?? '';
        await _serve(request, _payload());
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = _bytesLength;
      for (var offset = 0; offset < _bytesLength; offset += 2048) {
        request.response.add(_payload().sublist(offset, offset + 2048));
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      await request.response.close();
    });

    final outcome = await downloader().download(
      package: packageWith([source.url]),
      target: target,
      onProgress: (progress) {
        if (progress.received > 0) paused = true;
      },
      isPaused: () => paused,
    );

    expect(outcome.paused, isTrue);
    final partialLength = await target.length();
    expect(partialLength, greaterThan(0));
    expect(partialLength, lessThan(_bytesLength));

    paused = false;
    final resumed = await downloader().download(
      package: packageWith([source.url]),
      target: target,
      isPaused: () => false,
    );
    expect(resumed.paused, isFalse);
    expect(await target.readAsBytes(), _payload());
    expect(resumeRange, startsWith('bytes='));
    await source.close();
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('所有源都失败：抛出可读错误，且保留已下载文件', () async {
    final bad = await _FakeSource.start((request) async {
      request.response.statusCode = HttpStatus.internalServerError;
      await request.response.close();
    });
    await target.writeAsBytes(_payload().sublist(0, 100));

    await expectLater(
      downloader().download(
        package: packageWith([bad.url]),
        target: target,
        isPaused: () => false,
      ),
      throwsA(isA<DownloadFailure>().having((e) => e.message, 'message', contains('下载源'))),
    );
    expect(await target.length(), 100);
    await bad.close();
  });
}
